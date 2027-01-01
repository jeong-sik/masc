open Result.Syntax

type image = { media_type : string; data : string }
type message =
  | User of { text : string; images : image list }
  | Assistant of string

let image_of_json json =
  let* fields = Json_decode_fields.object_fields ~context:"image" ~required:[ "media_type"; "data" ] json in
  match List.assoc "data" fields, List.assoc "media_type" fields with
  | `String data, `String media_type ->
    (match Base64.decode data with
     | Ok bytes when String.equal (Base64.encode_string bytes) data ->
       (match Attachment_store.sniff_mime bytes with
        | Some mime when Attachment_store.media_kind_of_mime mime = Attachment_store.Image
                         && String.equal (Attachment_store.mime_to_string mime) media_type
                         && Option.is_some (Attachment_store.detect_image_dimensions bytes) ->
          Ok { media_type; data }
        | Some _ | None -> Error "image header and media_type must identify the same supported image")
     | Ok _ | Error _ -> Error "image data must be canonical Base64")
  | _ -> Error "an image requires data and media_type strings"

let message_of_json json =
  let* fields = Json_decode_fields.object_fields ~context:"message" ~required:[ "role"; "text" ] ~optional:[ "images" ] json in
  match List.assoc "role" fields, List.assoc "text" fields, List.assoc_opt "images" fields with
  | `String "assistant", `String text, None -> Ok (Assistant text)
  | `String "user", `String text, None -> Ok (User { text; images = [] })
  | `String "user", `String text, Some (`List (_ :: _ as values)) ->
    let rec read acc = function
      | [] -> Ok (User { text; images = List.rev acc })
      | value :: rest ->
        let* image = image_of_json value in
        read (image :: acc) rest
    in
    read [] values
  | _ -> Error "expected user or assistant text, with optional nonempty images on user turns only"

let message_to_json = function
  | Assistant text -> `Assoc [ "role", `String "assistant"; "text", `String text ]
  | User { text; images } ->
    let image_json { media_type; data } =
      `Assoc [ "media_type", `String media_type; "data", `String data ]
    in
    let fields = [ "role", `String "user"; "text", `String text ] in
    `Assoc (match images with
      | [] -> fields
      | _ :: _ -> fields @ [ "images", `List (List.map image_json images) ])

type unconfigured_policy =
  | Wait_when_unconfigured
  | Refuse_when_unconfigured

(* Every request in this file comes from [Request.of_json]: the record is
   private here as it is in the interface. [of_json] keeps the schema
   canonical, so two requests with equal canonical bodies write the same JSON
   and have the same [digest]. *)
module Request : sig
  type t = private
    { request_id : string
    ; output : string
    ; system : string option
    ; messages : message list
    ; schema : Yojson.Safe.t option
    ; unconfigured : unconfigured_policy
    }
  val of_json : Yojson.Safe.t -> (t, string) result
end = struct
  type t =
    { request_id : string
    ; output : string
    ; system : string option
    ; messages : message list
    ; schema : Yojson.Safe.t option
    ; unconfigured : unconfigured_policy
    }

  let of_json json =
    let* fields = Json_decode_fields.object_fields ~context:"exact_output request"
      ~required:[ "kind"; "request_id"; "output"; "messages" ]
      ~optional:[ "system"; "schema"; "unconfigured" ] json in
    let text key =
      match List.assoc_opt key fields with
      | Some (`String value) when String.trim value <> "" -> Ok value
      | Some _ | None -> Error (key ^ " requires a non-blank string")
    in
    let* () =
      match List.assoc_opt "kind" fields with
      | Some (`String "exact_output") -> Ok ()
      | Some _ | None -> Error "kind must be exact_output"
    in
    let* request_id = text "request_id" in
    let* output = text "output" in
    let* system =
      match List.assoc_opt "system" fields with
      | None | Some `Null -> Ok None
      | Some (`String value) -> Ok (Some value)
      | Some _ -> Error "system must be a string"
    in
    let* messages =
      match List.assoc_opt "messages" fields with
      | Some (`List (_ :: _ as values)) ->
        let rec loop acc = function
          | [] -> Ok (List.rev acc)
          | value :: rest ->
            let* message = message_of_json value in
            loop (message :: acc) rest
        in
        loop [] values
      | Some _ | None -> Error "messages requires at least one conversation message"
    in
    let* schema = match List.assoc_opt "schema" fields with
      | None -> Ok None
      | Some (`Assoc _ as schema) -> Lane_addon_action.canonical schema |> Result.map Option.some
      | Some _ -> Error "request schema must be a JSON object" in
    let* unconfigured =
      match List.assoc_opt "unconfigured" fields with
      | None | Some `Null | Some (`String "wait") -> Ok Wait_when_unconfigured
      | Some (`String "refuse") -> Ok Refuse_when_unconfigured
      | Some _ -> Error "unconfigured must be wait or refuse"
    in
    Ok { request_id; output; system; messages; schema; unconfigured }
end

type request = Request.t = private
  { request_id : string
  ; output : string
  ; system : string option
  ; messages : message list
  ; schema : Yojson.Safe.t option
  ; unconfigured : unconfigured_policy
  }

let request_of_json = Request.of_json

let request_to_json request =
  `Assoc
    ([ "kind", `String "exact_output"
     ; "request_id", `String request.request_id
     ; "output", `String request.output
     ]
     @ (match request.system with None -> [] | Some system -> [ "system", `String system ])
     @ [ "messages", `List (List.map message_to_json request.messages) ]
     @ (match request.schema with None -> [] | Some schema -> ["schema",schema])
     @ (match request.unconfigured with
        | Wait_when_unconfigured -> []
        | Refuse_when_unconfigured -> [ "unconfigured", `String "refuse" ]))

let digest request = Agent_core_sha256.hex (Yojson.Safe.to_string (request_to_json request))

(* A request with the digest of that same request. Proofs and records name a
   request only by its [request_id] and [digest], so every read or write that
   binds a proof or a record to a request takes this value. [make] is the only
   way to build one.

   The digest writes the whole request out as text. It is made the first time
   a read or write compares it, names a proof file with it or writes it into a
   new record, so a read that stops before any of these writes nothing out.
   One value belongs to one operation, which uses it from one flow at a time:
   a [Systhread_host.run] step runs on another thread while its caller waits.
   So no two threads force it at once. *)
module Digested : sig
  type t
  val make : request -> t
  val request : t -> request
  val digest : t -> string
end = struct
  type t = { request : request; digest : string Lazy.t }
  let make request = { request; digest = lazy (digest request) }
  let request t = t.request
  let digest t = Lazy.force t.digest
end

(* Baseline validation constructs one. [run] and the worker receipt path
   additionally check the original request's partial shape before delivery. *)
type checked = Yojson.Safe.t

let checked_json checked = checked

let schema_for_request ~(output:Lane_addon_types.exact_output) request =
  if output.name <> request.output then Error "exact output name does not match the request"
  else match request.schema,output.request_schema with
    | None,(Package_schema_only|Consumer_request_schema) -> Ok output.schema
    | Some _,Package_schema_only -> Error "the package output does not permit a consumer request schema"
    | Some schema,Consumer_request_schema -> Ok schema

let validate_consumer_shape ~schema answer =
  match Lane_addon_exact_shape.issue ~at:"$" schema answer with
  | None -> Ok answer
  | Some issue -> Error (Lane_addon_exact_shape.to_string issue)

let validate_answer ~output request answer =
  let* _ = schema_for_request ~output request in
  let* answer = Lane_addon_action.validate_input ~schema:output.Lane_addon_types.schema ~name:request.output answer in
  match request.schema with
  | None -> Ok answer
  | Some schema -> validate_consumer_shape ~schema answer

type input_refusal =
  | Input_capacity
  | Context_overflow
  | Invalid_request
  | Request_body_refused
[@@deriving enumerate]

type usage = { input_tokens : int; output_tokens : int }
type patch_walk_ref = { patch_id : string; walk_id : string }
type answered_by = Slot of string | Patch_walk of patch_walk_ref

type call_final =
  | Answered of { output : checked; answered_by : answered_by; usage : usage option }
  | Invalid_output of { detail : string }
  | Input_refused of input_refusal
  | Output_limit_reached of { detail : string }

type final =
  | Call_final of call_final
  | Outcome_unknown
  | Not_allowed of { reason : string }
  | Request_id_reused

(* Why a started attempt has no retained outcome. The record keeps it and a
   worker is told only [Outcome_unknown]. [Interrupted]: another server
   incarnation left the started marker. [Cut]: this process started the attempt
   and no longer runs it. [Raised]: the call raised after the marker was
   written. *)
type unknown_cause = Interrupted | Cut | Raised

let cause_to_string = function Interrupted -> "interrupted" | Cut -> "cut" | Raised -> "raised"
let cause_of_json = function
  | `String "interrupted" -> Ok Interrupted
  | `String "cut" -> Ok Cut
  | `String "raised" -> Ok Raised
  | _ -> Error "unknown Exact outcome requires interrupted, cut or raised cause"

type lane_unavailable =
  | Lane_unconfigured
  | Lane_off
  | No_admitted_slots
  | Lane_registry_unavailable of { detail : string }
  | Every_slot_held of { until : float }

type provider_refusal =
  | Provider_unavailable of { detail : string }
  | Provider_auth_refused of { detail : string }
  | Provider_configuration_refused of { detail : string }

type not_final =
  | Lane_unavailable of lane_unavailable
  | Provider_refused of provider_refusal
  | Patch_walk_unanswered of { patch_walks : patch_walk_ref list }
  | Attempt_in_progress

type attempt =
  | Final of final
  | Not_final of not_final

let input_refusal_to_string = function
  | Input_capacity -> "input_capacity"
  | Context_overflow -> "context_overflow"
  | Invalid_request -> "invalid_request"
  | Request_body_refused -> "request_body_refused"

let input_refusal_of_string s = List.find_opt (fun v -> String.equal (input_refusal_to_string v) s) all_of_input_refusal

let usage_to_json { input_tokens; output_tokens } =
  `Assoc [ "input_tokens", `Int input_tokens; "output_tokens", `Int output_tokens ]

let patch_walk_to_json { patch_id; walk_id } =
  `Assoc [ "patch_id", `String patch_id; "walk_id", `String walk_id ]

let patch_walk_of_json json =
  let fields = match json with `Assoc fields -> fields | _ -> [] in
  let* () = Json_decode_fields.object_members ~context:"patch walk" ~required:["patch_id"; "walk_id"] fields in
  match List.assoc_opt "patch_id" fields, List.assoc_opt "walk_id" fields with
  | Some (`String patch_id), Some (`String walk_id) -> Ok { patch_id; walk_id }
  | (None | Some _), (None | Some _) -> Error "a patch walk is named by its patch_id and walk_id strings"

let patch_walks_to_json patch_walks = `List (List.map patch_walk_to_json patch_walks)

(* A record names patch walks only where they ended, so an empty list says
   nothing a host wrote. *)
let patch_walks_of_json = function
  | `List (_ :: _ as values) ->
    List.fold_right
      (fun value rest ->
         let* patch_walk = patch_walk_of_json value in
         let+ rest = rest in
         patch_walk :: rest)
      values (Ok [])
  | _ -> Error "ended patch walks must be a nonempty list"

let answered_by_field = function
  | Slot slot -> "slot", `String slot
  | Patch_walk patch_walk -> "patch_walk", patch_walk_to_json patch_walk

let final_status = function
  | Call_final (Answered _) -> "answered"
  | Call_final (Invalid_output _) -> "invalid_output"
  | Call_final (Input_refused _) -> "input_refused"
  | Call_final (Output_limit_reached _) -> "output_limit_reached"
  | Outcome_unknown -> "outcome_unknown"
  | Not_allowed _ -> "not_allowed"
  | Request_id_reused -> "request_id_reused"

let final_to_json final =
  let status = "status", `String (final_status final) in
  match final with
  | Call_final (Answered { output; answered_by; usage }) ->
    `Assoc
      ([ status; "output", output; answered_by_field answered_by ]
       @ match usage with None -> [] | Some usage -> [ "usage", usage_to_json usage ])
  | Call_final (Invalid_output { detail }) -> `Assoc [ status; "detail", `String detail ]
  | Call_final (Input_refused kind) ->
    `Assoc [ status; "kind", `String (input_refusal_to_string kind) ]
  | Call_final (Output_limit_reached { detail }) -> `Assoc [ status; "detail", `String detail ]
  | Outcome_unknown -> `Assoc [ status ]
  | Not_allowed { reason } -> `Assoc [ status; "reason", `String reason ]
  | Request_id_reused -> `Assoc [ status ]

(* The retained record reads back only what this module wrote; anything else is
   an unreadable record, not a guess. *)
let worker_final_shape json =
  let field key = match json with `Assoc fields -> List.assoc_opt key fields | _ -> None in
  let text key = match field key with Some (`String value) -> Ok value | _ -> Error ("final " ^ key) in
  let* status = text "status" in
  match status with
  | "answered" ->
    let* answered_by =
      match field "slot", field "patch_walk" with
      | Some (`String slot), None -> Ok (Slot slot)
      | None, Some patch_walk ->
        let+ patch_walk = patch_walk_of_json patch_walk in
        Patch_walk patch_walk
      | (None | Some _), (None | Some _) -> Error "final slot or patch_walk"
    in
    let* output = Option.to_result ~none:"final output" (field "output") in
    let* usage =
      match field "usage" with
      | None -> Ok None
      | Some (`Assoc [ "input_tokens", `Int input_tokens; "output_tokens", `Int output_tokens ]) ->
        Ok (Some { input_tokens; output_tokens })
      | Some _ -> Error "final usage"
    in
    Ok (Call_final (Answered { output; answered_by; usage }))
  | "invalid_output" -> let* detail = text "detail" in Ok (Call_final (Invalid_output { detail }))
  | "output_limit_reached" ->
    let* detail = text "detail" in
    if String.trim detail="" then Error "output limit requires non-blank detail"
    else Ok (Call_final (Output_limit_reached { detail }))
  | "input_refused" ->
    let* kind = text "kind" in
    Option.to_result ~none:"final kind" (input_refusal_of_string kind)
    |> Result.map (fun kind -> Call_final (Input_refused kind))
  | "outcome_unknown" -> Ok Outcome_unknown
  | "not_allowed" -> let* reason = text "reason" in Ok (Not_allowed { reason })
  | "request_id_reused" -> Ok Request_id_reused
  | other -> Error ("final status " ^ other)

let final_shape_of_json json =
  let* normalized = Lane_addon_action.canonical json in
  let* final = worker_final_shape normalized in
  let* encoded = Lane_addon_action.canonical (final_to_json final) in
  let* () = if encoded = normalized then Ok () else Error "invalid or unknown final result fields" in
  Ok final

let final_of_json ~schema json =
  let* final = final_shape_of_json json in
  match final with
  | Call_final (Answered {output;answered_by;usage}) ->
      let* output = Lane_addon_action.validate_input ~schema ~name:"model result" output in
      Ok (Call_final (Answered {output;answered_by;usage}))
  | Call_final (Invalid_output _ | Input_refused _ | Output_limit_reached _) | Outcome_unknown | Not_allowed _ | Request_id_reused -> Ok final

(* A granted consumer schema is a provider requirement with a partial shape
   guard, not a Declared_schema input contract. Original proofs use the same
   meaning as initial validation. Delivery independently rechecks the current
   package baseline and the original request's shape. *)
let original_final_of_json ~schema request json =
  match request.schema with
  | None -> final_of_json ~schema json
  | Some _ ->
      let* final = final_shape_of_json json in
      match final with
      | Call_final (Answered {output;answered_by;usage}) ->
          let* output = validate_consumer_shape ~schema output in
          Ok (Call_final (Answered {output;answered_by;usage}))
      | Call_final (Invalid_output _ | Input_refused _ | Output_limit_reached _)
      | Outcome_unknown | Not_allowed _ | Request_id_reused -> Ok final

let not_final_reason = function
  | Lane_unavailable Lane_unconfigured -> "lane_unconfigured"
  | Lane_unavailable Lane_off -> "lane_off"
  | Lane_unavailable No_admitted_slots -> "no_admitted_slots"
  | Lane_unavailable (Lane_registry_unavailable _) -> "lane_registry_unavailable"
  | Lane_unavailable (Every_slot_held _) -> "every_slot_held"
  | Provider_refused (Provider_unavailable _) -> "provider_unavailable"
  | Provider_refused (Provider_auth_refused _) -> "provider_auth_refused"
  | Provider_refused (Provider_configuration_refused _) -> "provider_configuration_refused"
  | Patch_walk_unanswered _ -> "patch_walk_unanswered"
  | Attempt_in_progress -> "attempt_in_progress"

let not_final_to_json not_final =
  let reason = "reason", `String (not_final_reason not_final) in
  match not_final with
  | Lane_unavailable (Lane_unconfigured | Lane_off | No_admitted_slots) | Attempt_in_progress ->
    `Assoc [ reason ]
  | Lane_unavailable (Every_slot_held { until }) -> `Assoc [ reason; "until", `Float until ]
  | Patch_walk_unanswered { patch_walks } ->
    `Assoc [ reason; "patch_walks", patch_walks_to_json patch_walks ]
  | Lane_unavailable (Lane_registry_unavailable { detail })
  | Provider_refused
      ( Provider_unavailable { detail }
      | Provider_auth_refused { detail }
      | Provider_configuration_refused { detail } ) -> `Assoc [ reason; "detail", `String detail ]

let not_final_of_json json =
  let fields = match json with `Assoc fields -> fields | _ -> [] in
  let exact required = Json_decode_fields.object_members ~context:"not-final reason" ~required fields in
  let detail () =
    let* () = exact ["reason"; "detail"] in
    match List.assoc_opt "detail" fields with
    | Some (`String detail) -> Ok detail
    | Some _ | None -> Error "a not-final reason with a detail needs it as a string" in
  let bare not_final = let+ () = exact ["reason"] in not_final in
  match List.assoc_opt "reason" fields with
  | Some (`String "lane_unconfigured") -> bare (Lane_unavailable Lane_unconfigured)
  | Some (`String "lane_off") -> bare (Lane_unavailable Lane_off)
  | Some (`String "no_admitted_slots") -> bare (Lane_unavailable No_admitted_slots)
  | Some (`String "attempt_in_progress") -> bare Attempt_in_progress
  | Some (`String "patch_walk_unanswered") ->
    let* () = exact ["reason"; "patch_walks"] in
    let* patch_walks =
      Option.to_result ~none:"patch_walk_unanswered needs its patch_walks"
        (List.assoc_opt "patch_walks" fields) in
    let+ patch_walks = patch_walks_of_json patch_walks in
    Patch_walk_unanswered { patch_walks }
  | Some (`String "lane_registry_unavailable") ->
    let* detail = detail () in Ok (Lane_unavailable (Lane_registry_unavailable { detail }))
  | Some (`String "every_slot_held") ->
    let* () = exact ["reason"; "until"] in
    (* The store writes a whole number as an integer
       (Lane_addon_action.canonical), and a reset a provider states in whole
       seconds, as Claude Code does, is one. *)
    let seconds = match List.assoc_opt "until" fields with
      | Some (`Float until) -> Some until
      | Some (`Int until) -> Some (float_of_int until)
      | Some (`Intlit digits) -> float_of_string_opt digits
      | Some _ | None -> None in
    (match seconds with
     | Some until when Float.is_finite until && Float.compare until 0.0 > 0 ->
       Ok (Lane_unavailable (Every_slot_held { until }))
     | Some _ | None -> Error "every_slot_held needs until as a positive finite number of seconds")
  | Some (`String "provider_unavailable") ->
    let* detail = detail () in Ok (Provider_refused (Provider_unavailable { detail }))
  | Some (`String "provider_auth_refused") ->
    let* detail = detail () in Ok (Provider_refused (Provider_auth_refused { detail }))
  | Some (`String "provider_configuration_refused") ->
    let* detail = detail () in Ok (Provider_refused (Provider_configuration_refused { detail }))
  | Some (`String reason) -> Error ("not a not-final reason of this host: " ^ reason)
  | Some _ | None -> Error "a not-final reason is an object with a string reason"

type call_outcome =
  | Call_ended of call_final
  | Call_refused of provider_refusal

type execution_result = { outcome : call_outcome; receipt : Keeper_exact_walk_receipt.t }
type call = validate:(Yojson.Safe.t -> (checked, string) result) -> execution_result
type dispatch = Measurement | Generation
type runner = before_dispatch:(dispatch -> (unit, string) result) ->
  after_failed_call:(string -> unit) ->
  lane_key:string -> schema:Yojson.Safe.t ->
  size_refused:Keeper_exact_walk_receipt.http_slot list -> request -> (call, lane_unavailable) result

type recorded_attempt =
  | Started of string
  | Deferred of not_final
  | Completed_call of call_final
  | Filled of { patch_walks : patch_walk_ref list; final : call_final }
      (* The ends of these patch walks decided the request. No call was made,
         so it has no proof. *)
  | Unknown_interrupted
  | Unknown_cut
  | Unknown_raised of string
  | Delivery_refused of { reason : string }
  | Reused

let recorded_attempt_to_json =
  let unknown cause = ["status", `String "outcome_unknown"; "cause", `String (cause_to_string cause)] in
  function
  | Started incarnation -> `Assoc ["started", `String incarnation]
  | Deferred reason -> not_final_to_json reason
  | Completed_call final -> final_to_json (Call_final final)
  | Filled {patch_walks; final} ->
    `Assoc ["filled", `Assoc ["patch_walks", patch_walks_to_json patch_walks;
      "final", final_to_json (Call_final final)]]
  | Unknown_interrupted -> `Assoc (unknown Interrupted)
  | Unknown_cut -> `Assoc (unknown Cut)
  | Unknown_raised text -> `Assoc (unknown Raised @ ["exception", `String text])
  | Delivery_refused {reason} -> final_to_json (Not_allowed {reason})
  | Reused -> final_to_json Request_id_reused

let recorded_attempt_of_json json =
  let* normalized = Lane_addon_action.canonical json in
  let* attempt = match normalized with
    | `Assoc ["started", `String incarnation]
        when String.length incarnation = 32 && String.for_all (function
          | '0'..'9' | 'a'..'f' -> true | _ -> false) incarnation -> Ok (Started incarnation)
    | `Assoc ["filled", `Assoc fields] ->
        let* () = Json_decode_fields.object_members ~context:"filled Exact attempt"
          ~required:["patch_walks"; "final"] fields in
        (match List.assoc_opt "patch_walks" fields, List.assoc_opt "final" fields with
         | Some patch_walks, Some final ->
             let* patch_walks = patch_walks_of_json patch_walks in
             let* final = final_shape_of_json final in
             (match final with
              | Call_final final -> Ok (Filled {patch_walks; final})
              | Outcome_unknown | Not_allowed _ | Request_id_reused ->
                  Error "a filled Exact attempt ends as a call does")
         | None, (None | Some _) | Some _, None -> Error "a filled Exact attempt has no final")
    | `Assoc fields when List.assoc_opt "status" fields = Some (`String "outcome_unknown") ->
        let* cause = match List.assoc_opt "cause" fields with
          | Some cause -> cause_of_json cause
          | None -> Error "unknown Exact attempt has no host cause" in
        (match cause, List.assoc_opt "exception" fields with
         | Interrupted, None -> Ok Unknown_interrupted
         | Cut, None -> Ok Unknown_cut
         | Raised, Some (`String text) when String.trim text <> "" -> Ok (Unknown_raised text)
         | (Interrupted | Cut), Some _ | Raised, (None | Some _) ->
             Error "only a raised Exact attempt requires nonblank exception evidence")
    | `Assoc fields when List.mem_assoc "status" fields ->
        let* final = final_shape_of_json normalized in
        (match final with
         | Call_final final -> Ok (Completed_call final)
         | Not_allowed {reason} -> Ok (Delivery_refused {reason})
         | Request_id_reused -> Ok Reused
         | Outcome_unknown -> Error "unknown Exact attempt has no host cause")
    | `Assoc _ -> let* reason = not_final_of_json normalized in Ok (Deferred reason)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Error "retained Exact attempt requires an outcome or incarnation marker" in
  let* encoded = Lane_addon_action.canonical (recorded_attempt_to_json attempt) in
  if Yojson.Safe.equal encoded normalized then Ok attempt
  else Error "retained Exact attempt has unknown or inconsistent fields"

(* Final wire values remain worker-shaped. The cause and raised text belong
   to the typed attempt that established that final. *)
type record =
  { digest : string
  ; request : Yojson.Safe.t
  ; attempts : recorded_attempt list
  ; final : final option
  }

let record_to_json ~declaration_id ~request_id record =
  `Assoc
    [ "declaration_id", `String declaration_id
    ; "request_id", `String request_id
    ; "digest", `String record.digest
    ; "request", record.request
    ; "attempts", `List (List.map recorded_attempt_to_json record.attempts)
    ; "final", (match record.final with None -> `Null | Some final -> final_to_json final)
    ]

let record_of_json = function
  | `Assoc fields ->
    let* digest =
      match List.assoc_opt "digest" fields with Some (`String value) -> Ok value | _ -> Error "record digest"
    in
    let* request = Option.to_result ~none:"record request" (List.assoc_opt "request" fields) in
    let* attempts =
      match List.assoc_opt "attempts" fields with
      | Some (`List values) ->
        let rec loop acc = function
          | [] -> Ok (List.rev acc)
          | value :: rest ->
            let* attempt = recorded_attempt_of_json value in
            loop (attempt :: acc) rest
        in
        loop [] values
      | _ -> Error "record attempts"
    in
    let* final =
      match List.assoc_opt "final" fields with
      | Some `Null -> Ok None
      | Some final -> final_shape_of_json final |> Result.map Option.some
      | None -> Error "record final"
    in
    Ok { digest; request; attempts; final }
  | _ -> Error "record must be an object"

let bound_record ~declaration_id bound wire =
    let request = Digested.request bound in
    let* wire = Lane_addon_action.canonical wire in
    let* record = record_of_json wire in
    let* encoded = Lane_addon_action.canonical
      (record_to_json ~declaration_id ~request_id:request.request_id record) in
    let* () = if Yojson.Safe.equal wire encoded then Ok ()
      else Error "retained Exact record has different identity or unknown fields" in
    let* original = request_of_json record.request in
    let* expected = Lane_addon_action.canonical (request_to_json request) in
    let* captured = Lane_addon_action.canonical (request_to_json original) in
    (* Both requests come from [Request.of_json], so equal canonical bodies
       have equal digests. Comparing the record's digest with the caller's
       once also covers the original's. *)
    let* () = if Yojson.Safe.equal captured record.request && Yojson.Safe.equal captured expected
        && String.equal record.digest (Digested.digest bound) then Ok ()
      else Error "retained Exact record differs from the original request or digest" in
    Ok record

let original_schema ~declaration_id ~schema request =
  let* _ = Runtime_schema.addon_lane ~declaration_id ~output:request.output in
  let* schema = Lane_addon_action.canonical schema in
  let* () = match schema with `Assoc _ -> Ok () | _ -> Error "original Exact schema must be an object" in
  let* () = match request.schema with
    | Some original when not (Yojson.Safe.equal original schema) ->
      Error "retained observation schema differs from its original request grant"
    | Some _ | None -> Ok () in
  Ok schema

(* An answer is named by what gave it: the slot of a call, or the one patch
   walk that filled the request. *)
let answerer_of_attempt = function
  | Completed_call (Answered {answered_by = Slot _; _}) -> Ok ()
  | Completed_call (Answered {answered_by = Patch_walk _; _}) ->
      Error "a called Exact attempt names a patch walk as its answerer"
  | Filled {patch_walks = [patch_walk]; final = Answered {answered_by = Patch_walk answered; _}}
    when patch_walk = answered -> Ok ()
  | Filled {final = Answered {answered_by = Slot _ | Patch_walk _; _}; patch_walks = _} ->
      Error "a filled Exact answer is not from its one patch walk"
  | Filled {final = Invalid_output _ | Input_refused _ | Output_limit_reached _; patch_walks = _}
  | Completed_call (Invalid_output _ | Input_refused _ | Output_limit_reached _)
  | Started _ | Deferred _ | Unknown_interrupted | Unknown_cut | Unknown_raised _
  | Delivery_refused _ | Reused -> Ok ()

(* The attempts of a record agree with its final: every attempt before the one
   that decided was deferred, and the final is what that attempt says. Without
   a final only the last attempt may still be started. *)
let validate_record record =
  let* () = List.fold_left (fun state attempt -> let* () = state in answerer_of_attempt attempt)
    (Ok ()) record.attempts in
  let rec deferred_only = function
    | [] -> Ok ()
    | Deferred _ :: rest -> deferred_only rest
    | (Started _ | Completed_call _ | Filled _ | Unknown_interrupted | Unknown_cut
      | Unknown_raised _ | Delivery_refused _ | Reused) :: _ -> Error "original Exact request has inconsistent attempt order" in
  let rec without_delivery_refusals = function
    | Delivery_refused _ :: rest -> without_delivery_refusals rest
    | ([] | (Started _ | Deferred _ | Completed_call _ | Filled _ | Unknown_interrupted
        | Unknown_cut | Unknown_raised _ | Reused) :: _) as attempts -> attempts in
  match record.final with
  | None ->
      (match List.rev record.attempts with
       | Started _ :: earlier -> deferred_only earlier
       | ([] | (Deferred _ | Completed_call _ | Filled _ | Unknown_interrupted | Unknown_cut
           | Unknown_raised _ | Delivery_refused _ | Reused) :: _) as attempts ->
           deferred_only attempts)
  | Some final ->
      let attempts = match final with
        | Call_final _ | Outcome_unknown | Request_id_reused ->
            without_delivery_refusals (List.rev record.attempts)
        | Not_allowed _ -> List.rev record.attempts in
      let decided_by ~earlier decided =
        let* () = deferred_only earlier in
        let* actual = Lane_addon_action.canonical (final_to_json decided) in
        let* expected = Lane_addon_action.canonical (final_to_json final) in
        if Yojson.Safe.equal actual expected then Ok ()
        else Error "original Exact final differs from its determining attempt" in
      match attempts, final with
      | (Completed_call final | Filled {final; patch_walks = _}) :: earlier, _ ->
          decided_by ~earlier (Call_final final)
      | (Unknown_interrupted | Unknown_cut | Unknown_raised _) :: earlier, _ ->
          decided_by ~earlier Outcome_unknown
      | Delivery_refused {reason} :: earlier, _ -> decided_by ~earlier (Not_allowed {reason})
      | Reused :: earlier, _ -> decided_by ~earlier Request_id_reused
      | ([] | Deferred _ :: _), Not_allowed _ -> deferred_only attempts
      | [], (Call_final _ | Outcome_unknown | Request_id_reused)
      | Started _ :: _, _
      | Deferred _ :: _, (Call_final _ | Outcome_unknown | Request_id_reused) ->
          Error "original Exact final has no completed determining attempt"

(* The host link belongs to the original request owner, not to a worker
   evidence address. Canonical tagged tuples keep both ID spaces unambiguous. *)
let proof_tuple values = Yojson.Safe.to_string (`List values)
let proof_instance_id ~declaration_id =
  proof_tuple [`String "exact-original-execution"; `String declaration_id]
(* A proof file is named by its original request's [request_id] and
   [digest]. *)
let proof_request_key ~request_id ~digest =
  proof_tuple [`String "original-request"; `String request_id; `String digest]
(* The proof functions below take a [Digested.t]. The entry point of an
   operation makes it once and every proof it reads or writes shares it. *)
let proof_key ~declaration_id bound =
  proof_instance_id ~declaration_id,
  proof_request_key ~request_id:(Digested.request bound).request_id
    ~digest:(Digested.digest bound)

let proof_directory ~declaration_id =
  Lane_addon_store.host_result_directory ~instance_id:(proof_instance_id ~declaration_id)

let outcome_to_json = function
  | Call_ended final -> final_to_json (Call_final final)
  | Call_refused refusal -> not_final_to_json (Provider_refused refusal)

let attempt_of_outcome = function
  | Call_ended final -> Final (Call_final final)
  | Call_refused refusal -> Not_final (Provider_refused refusal)

let outcome_of_json ~schema request json =
  match json with
  | `Assoc fields when List.mem_assoc "status" fields ->
      let* final = original_final_of_json ~schema request json in
      (match final with
       | Call_final final -> Ok (Call_ended final)
       | Outcome_unknown | Not_allowed _ | Request_id_reused ->
           Error "original execution proof must retain an actual call outcome")
  | `Assoc _ ->
      let* reason = not_final_of_json json in
      (match reason with
       | Provider_refused refusal -> Ok (Call_refused refusal)
       | Lane_unavailable _ | Patch_walk_unanswered _ | Attempt_in_progress ->
           Error "original execution proof cannot grant a never-started call")
  | _ -> Error "original execution outcome must be an object"

let validate_execution (execution : execution_result) =
  match execution.outcome, Keeper_exact_walk_receipt.answered_slot execution.receipt with
  | Call_ended (Answered {answered_by = Slot slot; _}), Some observed when String.equal slot observed -> Ok ()
  | Call_ended (Answered {answered_by = Slot _ | Patch_walk _; _}), (None | Some _) ->
      Error "original answer differs from its execution receipt"
  | (Call_ended (Invalid_output _ | Input_refused _ | Output_limit_reached _) | Call_refused _), None -> Ok ()
  | (Call_ended (Invalid_output _ | Input_refused _ | Output_limit_reached _) | Call_refused _), Some _ ->
      Error "original failure cannot retain a successful execution receipt"

(* A proof names its request by [request_id] and [digest] and holds no
   request body, so its size does not follow the request's
   (RFC exact-request-skips-a-slot-that-refused-its-input, section 3.3). *)
let proof_version = 2

let proof_to_json ~store ~declaration_id bound ~schema ~attempt_ordinal execution =
  let request = Digested.request bound in
  `Assoc ["version", `Int proof_version; "kind", `String "exact-original-execution";
    "store_root", `String (Lane_addon_store.root store); "declaration_id", `String declaration_id;
    "request_id", `String request.request_id; "digest", `String (Digested.digest bound);
    "schema", schema; "attempt_ordinal", `Int attempt_ordinal;
    "outcome", outcome_to_json execution.outcome;
    "receipt", Keeper_exact_walk_receipt.to_json execution.receipt]

let decode_proof ~store ~declaration_id bound ~attempt_ordinal json =
  let request = Digested.request bound in
  let* stored = match json with
    | `Assoc fields -> Ok fields
    | _ -> Error "original execution proof must be an object" in
  (* The version is checked before the receipt, schema and outcome are
     decoded, so none of them is read from a proof of another version.
     Canonical turns an integral float into an integer, so the integer
     fields are read from the JSON as stored. *)
  let* () = match List.assoc_opt "version" stored with
    | Some (`Int version) when version = proof_version -> Ok ()
    | Some _ | None ->
      Error (Printf.sprintf "original execution proof is not version %d" proof_version) in
  let* () = match List.assoc_opt "attempt_ordinal" stored with
    | Some (`Int ordinal) when ordinal = attempt_ordinal -> Ok ()
    | Some _ | None -> Error "original execution proof lacks its integer attempt ordinal" in
  let* receipt = match List.assoc_opt "receipt" stored with
    | Some receipt -> Keeper_exact_walk_receipt.of_json receipt
    | None -> Error "missing original execution receipt" in
  let* normalized = Lane_addon_action.canonical json in
  let field name = match normalized with
    | `Assoc fields -> Option.to_result ~none:("missing original execution " ^ name) (List.assoc_opt name fields)
    | _ -> Error "original execution proof must be an object" in
  let* schema = field "schema" in
  let* () = match schema with `Assoc _ -> Ok () | _ -> Error "original execution schema must be an object" in
  let* () = match request.schema with
    | Some granted -> let* granted = Lane_addon_action.canonical granted in
        if Yojson.Safe.equal schema granted then Ok () else Error "original execution differs from its request schema"
    | None -> Ok () in
  let* outcome = field "outcome" in
  let* outcome = outcome_of_json ~schema request outcome in
  let execution = {outcome; receipt} in
  let* () = validate_execution execution in
  let* encoded = Lane_addon_action.canonical
    (proof_to_json ~store ~declaration_id bound ~schema ~attempt_ordinal execution) in
  if Yojson.Safe.equal normalized encoded then Ok (schema, execution)
  else Error "original execution proof has unknown, conflicting or rebound identity fields"

(* One existing Store link retains this original request's sparse ordered
   completed attempts. Losing the Exact index cannot hide an earlier proof
   merely because its ordinal was greater than one. This is not a work index. *)
let proofs_to_json ~store ~declaration_id bound proofs =
  `Assoc ["version",`Int 1; "kind",`String "exact-original-executions";
    "executions",`List (List.map (fun (attempt_ordinal,schema,execution) ->
      proof_to_json ~store ~declaration_id bound ~schema ~attempt_ordinal execution) proofs)]

let decode_proofs ~store ~declaration_id bound = function
  | None -> Ok []
  | Some wire ->
    let* normalized=Lane_addon_action.canonical wire in
    let* values=match wire with
      | `Assoc fields -> (match List.assoc_opt "executions" fields with
          | Some (`List (_::_ as values)) -> Ok values
          | Some _ | None -> Error "original execution link requires nonempty completed attempts")
      | _ -> Error "original execution link must be an object" in
    let* _,proofs=List.fold_left (fun state wire ->
      let* previous,proofs=state in
      let* normalized_entry=Lane_addon_action.canonical wire in
      let* attempt_ordinal=match normalized_entry with
        | `Assoc fields -> (match List.assoc_opt "attempt_ordinal" fields with
            | Some (`Int ordinal) when ordinal>previous -> Ok ordinal
            | Some _ | None -> Error "original execution ordinals must be positive and strictly increasing")
        | _ -> Error "original execution attempt must be an object" in
      let* schema,execution=decode_proof ~store ~declaration_id bound ~attempt_ordinal wire in
      Ok (attempt_ordinal,(attempt_ordinal,schema,execution)::proofs)) (Ok (0,[])) values in
    let proofs=List.rev proofs in
    let* encoded=Lane_addon_action.canonical (proofs_to_json ~store ~declaration_id bound proofs) in
    if Yojson.Safe.equal normalized encoded then Ok proofs
    else Error "original execution link has unknown or conflicting fields"

let load_proofs ~store ~declaration_id bound =
  let instance_id,request_id=proof_key ~declaration_id bound in
  let* wire=Lane_addon_store.load_host_result store ~instance_id ~request_id in
  decode_proofs ~store ~declaration_id bound wire

let selected_proof ~attempt_ordinal proofs =
  List.find_map (fun (ordinal,schema,execution) ->
    if ordinal=attempt_ordinal then Some (schema,execution) else None) proofs

let proof_matches_attempt record (ordinal,_schema,execution) =
  match List.nth_opt record.attempts (ordinal-1) with
  | None -> Error "original execution proof has no matching started attempt"
  | Some (Started _) -> Ok ()
  | Some (Filled _) -> Error "a request filled by a patch walk has no execution proof"
  | Some (Deferred _ | Completed_call _ | Unknown_interrupted | Unknown_cut | Unknown_raised _
    | Delivery_refused _ | Reused as original) ->
    let* original=Lane_addon_action.canonical (recorded_attempt_to_json original) in
    let* outcome=Lane_addon_action.canonical (outcome_to_json execution.outcome) in
    let* ()=if Yojson.Safe.equal original outcome then Ok ()
      else Error "original attempt differs from its retained execution proof" in
    (match execution.outcome,record.final with
     | Call_refused _, (None | Some _) -> Ok ()
     | Call_ended _, Some (Call_final final) ->
       let* retained=Lane_addon_action.canonical (final_to_json (Call_final final)) in
       if Yojson.Safe.equal retained outcome then Ok ()
       else Error "original final differs from its completed execution proof"
     | Call_ended _, (None | Some (Outcome_unknown | Not_allowed _ | Request_id_reused)) ->
       Error "completed terminal attempt has no matching original final")

let bind_proofs record proofs =
  List.fold_left (fun state proof -> let* ()=state in proof_matches_attempt record proof) (Ok ()) proofs

let bound_proofs ~store ~declaration_id bound record =
  let* proofs=load_proofs ~store ~declaration_id bound in
  let* ()=bind_proofs record proofs in
  Ok proofs

module Retained_key = struct
  type t = { declaration_id : string; request_id : string; digest : string }

  let of_record = function
    | `Assoc fields ->
      let text name = match List.assoc_opt name fields with
        | Some (`String value) -> Ok value
        | Some _ | None -> Error ("record " ^ name) in
      let* declaration_id = text "declaration_id" in
      let* request_id = text "request_id" in
      let* digest = text "digest" in
      Ok { declaration_id; request_id; digest }
    | _ -> Error "record must be an object"

  let proof_path key =
    Lane_addon_store.host_result_path
      ~instance_id:(proof_instance_id ~declaration_id:key.declaration_id)
      ~request_id:(proof_request_key ~request_id:key.request_id ~digest:key.digest)
end

let proof_store_roots = function
  | `Assoc fields ->
    (match List.assoc_opt "executions" fields with
     | Some (`List entries) ->
       List.filter_map (function
         | `Assoc entry ->
           (match List.assoc_opt "store_root" entry with
            | Some (`String root) -> Some root
            | Some _ | None -> None)
         | _ -> None) entries
     | Some _ | None -> [])
  | _ -> []

(* The record kept under [request_id], bound to the request it was made for. *)
let retained_record ~declaration_id ~request_id wire =
  let* stored = record_of_json wire in
  let* original = request_of_json stored.request in
  let* () = if String.equal original.request_id request_id then Ok ()
    else Error "retained Exact record has a different original request ID" in
  let* record = bound_record ~declaration_id (Digested.make original) wire in
  let* () = validate_record record in
  Ok (original, record)

let retained_request ~store ~declaration_id ~request_id =
  let* wire = Lane_addon_store.load_exact_request store ~declaration_id ~request_id in
  match wire with
  | None -> Ok None
  | Some wire ->
    let* request, record = retained_record ~declaration_id ~request_id wire in
    Ok (Some (request, record.digest))

(* The reads [run] applies to a retained record and its proof link, in the
   order a check beside a running server reads them: the record, the link,
   then the record again. The server writes attempt n to the record before
   proof n and removes no attempt, so the second record holds every attempt
   the link proves. Both records are bound to the request and digest the first
   one names. *)
let check_retained_record ~store ~first ~proof ~second =
  let* { Retained_key.declaration_id; _ } = Retained_key.of_record first in
  let* stored = record_of_json first in
  let* original = request_of_json stored.request in
  let bound = Digested.make original in
  let* _ = bound_record ~declaration_id bound first in
  let* record = bound_record ~declaration_id bound second in
  let* () = validate_record record in
  let* proofs = decode_proofs ~store ~declaration_id bound proof in
  bind_proofs record proofs

(* RFC-exact-request-skips-a-slot-that-refused-its-input 3.2. The HTTP slots
   whose provider refused this request for its size, read from its retained
   proofs. The newest proof that sent to a slot decides for that slot, and its
   refusal counts only when that proof sent the schema this run sends. *)
let size_refused_slots ~schema proofs =
  match Lane_addon_action.canonical schema with
  | Error _ -> []
  | Ok schema ->
    let same_schema sent = match Lane_addon_action.canonical sent with
      | Ok sent -> Yojson.Safe.equal sent schema
      | Error _ -> false in
    let _decided,refused=List.fold_left (fun state (_ordinal,sent,(execution : execution_result)) ->
      List.fold_left (fun (decided,refused) ((slot : Keeper_exact_walk_receipt.http_slot),answer) ->
        if List.mem slot.slot_id decided then decided,refused
        else slot.slot_id::decided,(match answer with
          | Keeper_exact_walk_receipt.Input_size_refused when same_schema sent -> slot::refused
          | Keeper_exact_walk_receipt.Input_size_refused | Keeper_exact_walk_receipt.Other_answer -> refused))
        state (Keeper_exact_walk_receipt.http_slot_answers execution.receipt))
      ([],[]) (List.rev proofs) in
    List.rev refused

let retain_proof ~store ~declaration_id bound ~schema ~attempt_ordinal execution =
  let* () = validate_execution execution in
  let json = proof_to_json ~store ~declaration_id bound ~schema ~attempt_ordinal execution in
  let* _ = decode_proof ~store ~declaration_id bound ~attempt_ordinal json in
  let* proofs=load_proofs ~store ~declaration_id bound in
  let* updated=match selected_proof ~attempt_ordinal proofs with
    | Some (original_schema,original) ->
      let* expected=Lane_addon_action.canonical json in
      let* actual=Lane_addon_action.canonical (proof_to_json ~store ~declaration_id bound
        ~schema:original_schema ~attempt_ordinal original) in
      if Yojson.Safe.equal expected actual then Ok proofs else Error "conflicting original execution proof"
    | None ->
      if List.exists (fun (ordinal,_,_) -> ordinal>attempt_ordinal) proofs
      then Error "original execution proof cannot insert an earlier completed attempt"
      else Ok (proofs @ [attempt_ordinal,schema,execution]) in
  let json=proofs_to_json ~store ~declaration_id bound updated in
  let* expected=Lane_addon_action.canonical json in
  let instance_id,request_id=proof_key ~declaration_id bound in
  let* ()=Lane_addon_store.save_host_result store ~instance_id ~request_id json in
  let* confirmed=load_proofs ~store ~declaration_id bound in
  let* confirmed=Lane_addon_action.canonical (proofs_to_json ~store ~declaration_id bound confirmed) in
  if Yojson.Safe.equal expected confirmed then Ok ()
  else Error "original execution proof changed before durable confirmation"

(* The ordinal of the attempt that decided the record, or of its last attempt
   when none did. A later refusal to deliver is an attempt of its own. *)
let latest_attempt_ordinal (record:record) =
  let rec last ordinal = function
    | Delivery_refused _ :: earlier -> last (ordinal-1) earlier
    | [] | (Started _ | Deferred _ | Completed_call _ | Filled _ | Unknown_interrupted
        | Unknown_cut | Unknown_raised _ | Reused) :: _ -> ordinal in
  let length=List.length record.attempts in
  match record.final with
  | Some (Call_final _ | Outcome_unknown | Request_id_reused) -> last length (List.rev record.attempts)
  | None | Some (Not_allowed _) -> length

type latest_execution =
  | Not_retained
  | Without_proof
  | Executed of { attempt_ordinal : int; schema : Yojson.Safe.t; execution : execution_result }

let latest_execution ~store ~declaration_id ~schema bound =
  let request = Digested.request bound in
  let* schema=original_schema ~declaration_id ~schema request in
  let* wire=Lane_addon_store.load_exact_request store ~declaration_id ~request_id:request.request_id in
  match wire with
  | None ->
    let* proofs=load_proofs ~store ~declaration_id bound in
    if proofs=[] then Ok Not_retained
    else Error "original execution proof has no original Exact request"
  | Some wire ->
    let* record=bound_record ~declaration_id bound wire in
    let* ()=validate_record record in
    let* proofs=bound_proofs ~store ~declaration_id bound record in
    let attempt_ordinal=latest_attempt_ordinal record in
    match selected_proof ~attempt_ordinal proofs with
    | None -> Ok Without_proof
    | Some (retained_schema,_) when not (Yojson.Safe.equal schema retained_schema) ->
      Error "original execution proof differs from the supplied original schema"
    | Some (_,execution) -> Ok (Executed {attempt_ordinal;schema;execution})

let read_latest_execution ~store ~declaration_id ~schema request =
  latest_execution ~store ~declaration_id ~schema (Digested.make request)

let read_latest_slot_observations ~store ~declaration_id ~schema request =
  let bound = Digested.make request in
  let* latest=latest_execution ~store ~declaration_id ~schema bound in
  match latest with
  | Not_retained | Without_proof -> Ok None
  | Executed {attempt_ordinal;schema;execution} ->
    let proof=proof_to_json ~store ~declaration_id bound ~schema
      ~attempt_ordinal execution in
    Lane_addon_exact_observation.read ~store ~declaration_id ~request_id:request.request_id
      ~attempt_ordinal ~proof

(* Requests this process is running, by store root, declaration and request.
   Only the base-path lease holder runs requests (see the interface), so a
   started attempt that is not here was cut off by a crash or a cancellation. *)
let in_flight : (string * string * string, unit) Hashtbl.t = Hashtbl.create 16
let in_flight_lock = Mutex.create ()

let claim key =
  Mutex.protect in_flight_lock (fun () ->
    if Hashtbl.mem in_flight key then false else (Hashtbl.replace in_flight key (); true))

let release key = Mutex.protect in_flight_lock (fun () -> Hashtbl.remove in_flight key)

(* Resolve existing parents before lexical missing suffixes, including .. .
   All claim users share this key; an alias must not acquire a second claim. *)
let rec claim_root path =
  match Unix.realpath path with
  | root -> Ok root
  | exception Unix.Unix_error (Unix.ENOENT,_,_) ->
    let parent=Filename.dirname path in
    if parent=path then Error "Exact claim root has no existing ancestor" else
    let+ parent=claim_root parent in
    (match Filename.basename path with
     | "." -> parent
     | ".." -> Filename.dirname parent
     | name -> Filename.concat parent name)
  | exception Unix.Unix_error (error,call,path) -> Error (call ^ " " ^ path ^ ": " ^ Unix.error_message error)
  | exception Sys_error detail -> Error detail
let claim_key ~store ~declaration_id ~request_id =
  Systhread_host.run ~label:"addon-exact-claim-root" (fun () ->
    let+ root=claim_root (Lane_addon_store.root store) in root,declaration_id,request_id)

let finish_record prior = function
  | Call_ended final ->
      {prior with attempts=prior.attempts @ [Completed_call final];
        final=Some (Call_final final)}
  | Call_refused refusal ->
      {prior with attempts=prior.attempts @ [Deferred (Provider_refused refusal)]}

(* Created once before the first started marker, shared by all roots and
   domains in this process. The lock guards only this short initialization;
   no Eio operation or caller-supplied function runs under it. *)
let incarnation_lock = Mutex.create ()
let process_incarnation = ref None
let incarnation () = Mutex.protect incarnation_lock (fun () ->
  match !process_incarnation with
  | Some incarnation -> incarnation
  | None ->
      let incarnation = Random_id.hex ~bytes:16 in
      process_incarnation := Some incarnation;
      incarnation)

type without_table = {
  ring : int;
  keep : unit -> (unit, string) result;
  leave : unit -> (attempt, string) result;
  check : Yojson.Safe.t -> (checked, string) result;
  unanswered : patch_walk_ref list -> (attempt, string) result;
  filled : patch_walk_ref list -> call_final -> (attempt, string) result;
}

(* The ring the next event of the request belongs to: walks that ended without
   an answer that counts close the ring that asked them. *)
let ring_of attempts =
  1 + List.length (List.filter (function
    | Deferred (Patch_walk_unanswered _) -> true
    | Deferred (Lane_unavailable _ | Provider_refused _ | Attempt_in_progress)
    | Started _ | Completed_call _ | Filled _ | Unknown_interrupted | Unknown_cut
    | Unknown_raised _ | Delivery_refused _ | Reused -> false) attempts)

let answered_by_lane = function
  | Call_final (Answered { answered_by = Slot _; _ }) -> true
  | Call_final (Answered { answered_by = Patch_walk _; _ }
               | Invalid_output _ | Input_refused _ | Output_limit_reached _)
  | Outcome_unknown | Not_allowed _ | Request_id_reused -> false

(* Resolution has not sent anything yet. A missing registry is temporary,
   and cannot establish the presence or absence of a table. *)
let has_table = function
  | Ok _ | Error (Lane_off | No_admitted_slots | Every_slot_held _) -> true
  | Error (Lane_unconfigured | Lane_registry_unavailable _) -> false

let run_with ~ended ~without_table ~store ~declaration_id
    ~(package : Lane_addon_types.package) ~runner request =
  let request_id = request.request_id in
  let* key = claim_key ~store ~declaration_id ~request_id in
  (* Identity precedes permission: even a refused request owns its id. *)
  if not (claim key) then Ok (ended (Not_final Attempt_in_progress))
  else Fun.protect ~finally:(fun () -> release key) (fun () ->
    let bound = Digested.make request in
    let save record =
      Systhread_host.run ~label:"addon-exact-request-save" (fun () ->
        Lane_addon_store.save_exact_request store ~declaration_id ~request_id
          (record_to_json ~declaration_id ~request_id record)) in
    let* retained = Systhread_host.run ~label:"addon-exact-request-load" (fun () ->
      Lane_addon_store.load_exact_request store ~declaration_id ~request_id) in
    let* retained = match retained with
      | None -> Ok None
      | Some json ->
        let* _, stored = retained_record ~declaration_id ~request_id json in
        Ok (Some stored) in
    match retained with
    | Some record when not (String.equal record.digest (Digested.digest bound)) -> Ok (ended (Final Request_id_reused))
    | None | Some _ ->
      let previous = match retained with
        | Some record -> record
        | None -> {digest = Digested.digest bound; request = request_to_json (Digested.request bound);
            attempts = []; final = None} in
      let* proofs=Systhread_host.run ~label:"addon-exact-proofs-load" (fun () ->
        bound_proofs ~store ~declaration_id bound previous) in
      let finish = finish_record in
      let* previous, recovered = match previous.final with
        | None ->
            (match List.rev previous.attempts with
             | Started started_by :: earlier ->
               let attempt_ordinal=List.length previous.attempts in
               (match selected_proof ~attempt_ordinal proofs with
                | None ->
                  let cause = if String.equal started_by (incarnation ())
                    then Unknown_cut else Unknown_interrupted in
                  let unknown={previous with attempts=List.rev earlier @ [cause]; final=Some Outcome_unknown} in
                  let* ()=save unknown in Ok (unknown,None)
                | Some (_original_schema, execution) ->
                  Eio.Cancel.protect (fun () ->
                    let finished=finish {previous with attempts=List.rev earlier} execution.outcome in
                    let* ()=save finished in
                    Ok (finished,Some (attempt_of_outcome execution.outcome))))
             | [] | (Deferred _ | Completed_call _ | Filled _ | Unknown_interrupted | Unknown_cut
                 | Unknown_raised _ | Delivery_refused _ | Reused) :: _ -> Ok (previous,None))
        | Some (Call_final _ | Outcome_unknown | Not_allowed _ | Request_id_reused) -> Ok (previous,None) in
      let deny reason =
        let refusal = Not_allowed {reason} in
        let record = match previous.final with
          | None -> {previous with final = Some refusal}
          | Some (Not_allowed _) -> previous
          | Some (Call_final _ | Outcome_unknown | Request_id_reused) ->
              (* A selection change cannot erase the original provider result. *)
              {previous with attempts = previous.attempts @ [Delivery_refused {reason}]} in
        let* () = save record in
        Ok (Final refusal) in
      let ended_as attempt = Result.map ended attempt in
      let keep () = match retained with
        | Some _ -> Ok ()
        | None -> save previous in
      match List.find_opt
        (fun (declared : Lane_addon_types.exact_output) -> String.equal declared.name request.output)
        package.exact_outputs with
      | None -> ended_as (deny ("the effective package declares no exact output " ^ request.output))
      | Some declared ->
        match schema_for_request ~output:declared request with
        | Error reason -> ended_as (deny reason)
        | Ok schema ->
        let* lane = Runtime_schema.addon_lane ~declaration_id ~output:request.output in
        let lane_key = Runtime_schema.exact_lane_key (Runtime_schema.Addon lane) in
        let validate = validate_answer ~output:declared request in
        let deliver = function
          | Call_final (Answered {output; answered_by; usage}) ->
              (match validate (checked_json output) with
               | Ok output -> Call_final (Answered {output; answered_by; usage})
               | Error detail -> Call_final (Invalid_output
                   {detail = "the retained answer does not match the package or the original request: " ^ detail}))
          | (Call_final (Invalid_output _ | Input_refused _ | Output_limit_reached _) | Outcome_unknown | Not_allowed _ | Request_id_reused)
            as final -> final in
        match previous.final, recovered with
        | Some final, (None | Some _)
          when declared.route = Lane_addon_types.Patch_only && answered_by_lane final ->
            ended_as (deny ("exact output " ^ request.output ^ " requires an answer from a patch walk"))
        | Some final, (None | Some _) -> Ok (ended (Final (deliver final)))
        | None, Some attempt -> Ok (ended attempt)
        | None, None ->
          Eio.Fiber.check ();
          (* The started marker says a generation request may be in flight, or
             that a call is publishing its proof. It is written when the call
             reaches a generation dispatch: after any provider admission wait,
             before the request is sent. It is taken back when that slot failed
             and the walk goes on, because the walk may then wait for a seat
             without a limit and has nothing in flight. So a call cut off while
             it waits leaves no marker, before its first request and between
             two of them alike, and the next run asks again. *)
          let started = ref false and marker_failure = ref None and failed_calls = ref [] in
          let mark_started () =
            if !started then Ok ()
            else
              match save {previous with attempts = previous.attempts @ [Started (incarnation ())]} with
              | Ok () -> started := true; marker_failure := None; Ok ()
              | Error detail -> marker_failure := Some detail; Error detail in
          let after_failed_call detail =
            failed_calls := detail :: !failed_calls;
            if !started then (
              (* Cleared before the save: whatever becomes of it, the next
                 dispatch writes the marker again. The save is protected: the
                 call has ended, and a cancellation that arrived meanwhile must
                 not leave it marked as in flight. *)
              started := false;
              match Eio.Cancel.protect (fun () -> save previous) with
              | Ok () -> ()
              | Error detail ->
                (* The marker stays on the record. A call cut off before the
                   next save then ends as one cut off in flight does. The walk
                   goes on, because a slot that is left may still answer. *)
                Log.Misc.warn "Exact started marker was not taken back: %s" detail) in
          let before_dispatch = function
            | Measurement -> Ok ()
            | Generation ->
              let+ () = mark_started () in
              (* The save yields. A retiring incarnation must not send after
                 it returns. A cancelled started attempt remains unknown. *)
              Eio.Fiber.check () in
          match runner ~before_dispatch ~after_failed_call ~lane_key ~schema
                  ~size_refused:(size_refused_slots ~schema proofs) request with
          | resolved when declared.route = Lane_addon_types.Patch_only && has_table resolved ->
            (* Resolution reads the live registry. Do not enter the returned
               call or ring around an operator's existing lane, even if off. *)
            ended_as (deny ("exact output " ^ request.output ^ " requires a patch but " ^ lane_key ^ " has a table"))
          | Error unavailable ->
            let defer reason =
              let* () = save {previous with attempts = previous.attempts @ [Deferred reason]} in
              Ok (Not_final reason) in
            let leave () =
              match request.unconfigured, unavailable with
              | Refuse_when_unconfigured, Lane_unconfigured ->
                deny ("exact lane " ^ lane_key ^ " is not configured in runtime.toml")
              | Refuse_when_unconfigured, Lane_off ->
                deny ("exact lane " ^ lane_key ^ " is turned off in runtime.toml")
              | Refuse_when_unconfigured, No_admitted_slots ->
                deny ("exact lane " ^ lane_key ^ " has no admitted model slots in runtime.toml")
              | Wait_when_unconfigured, (Lane_unconfigured | Lane_off | No_admitted_slots | Every_slot_held _ | Lane_registry_unavailable _)
              | Refuse_when_unconfigured, (Every_slot_held _ | Lane_registry_unavailable _) ->
                defer (Lane_unavailable unavailable) in
            (match unavailable with
             | Lane_unconfigured ->
               without_table
                 { ring = ring_of previous.attempts
                 ; keep
                 ; leave
                 ; check = validate
                 ; unanswered = (fun patch_walks ->
                     match patch_walks with
                     | [] -> Error "no patch walk was asked"
                     | _ :: _ -> defer (Patch_walk_unanswered {patch_walks}))
                 ; filled = (fun patch_walks final ->
                     let record =
                       {previous with attempts = previous.attempts @ [Filled {patch_walks; final}];
                         final = Some (Call_final final)} in
                     let* () = validate_record record in
                     let* () = save record in
                     Ok (Final (Call_final final))) }
             | Lane_off | No_admitted_slots | Every_slot_held _ | Lane_registry_unavailable _ ->
               ended_as (leave ()))
          | Ok call ->
            (* The request is retained before the first provider call. *)
            let* () = keep () in
            (* The save yields. A retiring incarnation must not enter a call
               after it returns. *)
            Eio.Fiber.check ();
            let slot_capture=Exact_lane_slot_capture.create ~owner:(Runtime_schema.Addon lane) () in
            (* The proof of an execution names the slots that failed. A run
               that ends without one keeps what they said in the log only. *)
            let log_failed_calls ending =
              match List.rev !failed_calls with
              | [] -> ()
              | failed ->
                Log.Misc.info "Exact request %s %s after %d failed call(s): %s"
                  request.request_id ending (List.length failed) (String.concat "; " failed) in
            let called =
              match Exact_lane_slot_capture.with_capture slot_capture (fun () -> call ~validate) with
              | execution ->
                  let recorded = match execution.outcome with
                    | Call_ended final -> Completed_call final
                    | Call_refused refusal -> Deferred (Provider_refused refusal) in
                  Ok (attempt_of_outcome execution.outcome, recorded, Some execution)
              | exception (Eio.Cancel.Cancelled _ as exn) ->
                  (* A run cut while it waited has nothing in flight and its
                     record reads as it did before, so the next run asks
                     again. A run cut in a call leaves its marker, and the
                     next run ends the request with an unknown outcome. *)
                  log_failed_calls "was cut";
                  raise exn
              | exception exn ->
                  let raised = Printexc.to_string exn in
                  (* The marker is what says a generation request may be in
                     flight. A call that raised without one has no outcome to
                     be unsure of: the run fails and writes no attempt, and
                     the next run reads the record as it was. *)
                  if !started then Ok (Final Outcome_unknown, Unknown_raised raised, None)
                  else Error ("the Exact call raised with no generation request in flight: " ^ raised) in
            (match !marker_failure, called with
             | None, Ok (_, _, Some _) -> ()
             | Some _, _ | None, (Error _ | Ok (_, _, None)) -> log_failed_calls "ended without a proof");
            match !marker_failure with
            | Some detail ->
              (* The marker save reported a failure, which stopped the call
                 before its dispatch. That is the host's own write failure,
                 not an outcome of the call. *)
              Error detail
            | None ->
            let* attempt, recorded, execution = called in
            Eio.Cancel.protect (fun () ->
              let* () = match execution with
                | None -> Ok ()
                | Some execution ->
                  let retained =
                    (* A proof is read against its started attempt, so a call
                       that ended without a marker writes one before its proof. *)
                    let* () = mark_started () in
                    Systhread_host.run ~label:"addon-exact-proof-retain" (fun () ->
                      retain_proof ~store ~declaration_id bound ~schema
                        ~attempt_ordinal:(List.length previous.attempts + 1) execution) in
                  if Result.is_error retained then log_failed_calls "ended without a proof";
                  retained in
              (* Optional observations have their own proof-bound link. A
                 failed diagnostic write cannot undo accepted original work. *)
              (match execution,Exact_lane_slot_capture.observations slot_capture with
               | Some execution,Some observations ->
                 let attempt_ordinal=List.length previous.attempts+1 in
                 let proof=proof_to_json ~store ~declaration_id bound ~schema ~attempt_ordinal execution in
                 (match Systhread_host.run ~label:"addon-exact-observation-retain" (fun () ->
                    Lane_addon_exact_observation.retain ~store ~declaration_id
                      ~request_id:request.request_id ~attempt_ordinal ~proof observations) with
                  | Ok () -> ()
                  | Error detail -> Log.Misc.warn "Exact slot observations were not retained: %s" detail)
               | None,_ | Some _,None -> ());
              let finished = match attempt with
                | Final final ->
                    {previous with attempts = previous.attempts @ [recorded]; final = Some final}
                | Not_final _ ->
                    {previous with attempts = previous.attempts @ [recorded]} in
              let* () = save finished in
              Ok (ended attempt)))

let run ~store ~declaration_id ~package ~runner request =
  run_with ~ended:Fun.id ~without_table:(fun open_request -> open_request.leave ())
    ~store ~declaration_id ~package ~runner request
