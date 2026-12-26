module Window = Browser_ego_native_window
open Result.Syntax
let ( >>= ) = Result.bind
type slot = {index:int;nonce:string;world_name:string;binding_name:string}
type context = {command_id:string;generation:string;original:Window.page;slots:slot list}
type cleanup = Not_attempted | Returned | Unconfirmed
type failure = {index:int;reason:Window.unconfirmed}
type outcome = Not_entered of failure | Entered_unconfirmed of failure
  | Completed of {expected:Window.expected;completion:Window.completion;cleanup:cleanup}
let source context = context.original
let expected context ~index ~current =
  let* slot = Option.to_result ~none:"native typing step is outside its fixed context"
    (List.find_opt (fun (slot:slot) -> slot.index=index) context.slots) in
  Window.prepare ~command_id:context.command_id ~generation:context.generation ~step_index:index
    ~source:context.original ~current ~nonce:slot.nonce ~world_name:slot.world_name ~binding_name:slot.binding_name
let prepare ~command_id ~generation ~source ~indices =
  match indices with
  | [] -> Error "invalid native typing step context"
  | first::_ ->
    if List.exists (fun index -> index<0) indices
        || List.length indices<>List.length (List.sort_uniq Int.compare indices)
    then Error "invalid native typing step context" else
    let slots=List.map (fun index ->
      let nonce=Random_id.hex ~bytes:16 in
      {index;nonce;world_name="masc.native.window." ^ nonce;binding_name="__mascNativeWindow_" ^ nonce}) indices in
    let context={command_id;generation;original=source;slots} in
    let* _=expected context ~index:first ~current:source in Ok context
let page_json (page:Window.page) = `Assoc (("spaceId",`Int page.space_id)::Browser_surface.ego_page_fields page.native)
let invocation context (slot:slot) = `Assoc ["commandId",`String context.command_id;
  "generation",`String context.generation;"stepIndex",`Int slot.index;"nonce",`String slot.nonce;
  "worldName",`String slot.world_name;"bindingName",`String slot.binding_name]
let arguments context =
  let contract=match context.slots with
    | [] -> `Null
    | first::_ -> (match expected context ~index:first.index ~current:context.original with
        | Ok expected -> Window.producer_contract expected | Error _ -> `Null) in
  `Assoc ["commandId",`String context.command_id;"generation",`String context.generation;
    "sourcePage",page_json context.original;"contract",contract;
    "slots",`List (List.map (fun (slot:slot) -> `Assoc ["index",`Int slot.index;"nonce",`String slot.nonce;
      "worldName",`String slot.world_name;"bindingName",`String slot.binding_name]) context.slots)]

let script = Browser_script_source.ego_type_window

let get name values = Option.to_result ~none:"incomplete private native typing capture" (List.assoc_opt name values)
let page value =
  let* values=Json_decode_fields.object_fields ~context:"native typing Page" ~required:["spaceId";"label";"targetId";"openedBy"] value in
  let* space_id=match List.assoc_opt "spaceId" values with Some (`Int id) when id>0 -> Ok id
    | _ -> Error "invalid private native typing Page" in
  let* native=Browser_surface.ego_page_of_json (`Assoc (List.remove_assoc "spaceId" values)) in
  Ok {Window.space_id;native}
let pre_raw = function
  | "page_identity"|"input_guard"|"page_enable"|"runtime_enable"|"frame_tree"|"isolated_world"
  | "add_binding"|"bootstrap_events"|"before_start"|"start_marker" -> true
  | _ -> false
let cleanup values = match List.assoc_opt "cleanup" values with
  | None -> Unconfirmed
  | Some (`Assoc ["kind",`String "not_attempted"]) -> Not_attempted
  | Some value ->
    (match Json_decode_fields.object_fields ~context:"native typing cleanup" ~required:["kind";"reply"] value with
     | Ok pairs when List.assoc "kind" pairs=`String "returned" && List.assoc "reply" pairs=`Assoc [] -> Returned
     | Ok _ | Error _ -> Unconfirmed)
let decode context ~index ~current value =
  let invalid="invalid private native typing capture" in
  let* values=Json_decode_fields.object_fields ~context:"native typing capture"
    ~required:["invocation";"entered";"phase";"sourcePage";"currentPage"]
    ~optional:["setup";"returned";"startReply";"endReply";"events";"cleanup"] value in
  let* slot=Option.to_result ~none:invalid (List.find_opt (fun (slot:slot) -> slot.index=index) context.slots) in
  let* observed_invocation=get "invocation" values >>= Json_decode_fields.object_fields ~context:"native typing invocation"
    ~required:["commandId";"generation";"stepIndex";"nonce";"worldName";"bindingName"] in
  let* ()=match invocation context slot with
    | `Assoc expected when List.sort compare observed_invocation=List.sort compare expected -> Ok ()
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _ -> Error invalid in
  let* actual_source=get "sourcePage" values >>= page in
  let* actual_current=get "currentPage" values >>= page in
  let* expected=expected context ~index ~current in
  let* ()=if actual_source=context.original && actual_current=current then Ok () else Error invalid in
  let* entered=match List.assoc_opt "entered" values with Some (`Bool entered)->Ok entered|_ -> Error invalid in
  let* phase=match List.assoc_opt "phase" values with Some (`String phase)->Ok phase|_ -> Error invalid in
  if not entered then
    if pre_raw phase && not (List.exists (fun key -> List.mem_assoc key values) ["returned";"endReply";"events"])
    then Ok (Not_entered {index;reason=Window.Native_failure}) else Error invalid
  else if not (List.mem phase ["raw_call";"end_marker";"interval_events";"captured"]) then Error invalid
  else
    let classify () =
      let field key values=Result.map_error (fun _ -> `Missing) (get key values) in
      let object_ required value=Result.map_error (fun _ -> `Missing)
        (Json_decode_fields.object_fields ~context:"native typing observation" ~required value) in
      let* setup=field "setup" values >>= object_ ["pageEnable";"runtimeEnable";"frameTree";"isolatedWorld";"addBinding";"events";"beforeStartFrameTree"] in
      let* page_enable=field "pageEnable" setup in let* runtime_enable=field "runtimeEnable" setup in
      let* frame_tree=field "frameTree" setup in let* isolated_world=field "isolatedWorld" setup in
      let* add_binding=field "addBinding" setup in let* bootstrap_events=field "events" setup in
      let* before_start_frame_tree=field "beforeStartFrameTree" setup in
      let* bootstrap=Window.bootstrap ~expected ~page_enable ~runtime_enable ~frame_tree ~isolated_world
        ~add_binding ~events:bootstrap_events ~before_start_frame_tree |> Result.map_error (fun reason -> `Reason reason) in
      let* returned=field "returned" values in
      let* returned=match returned with
        | `Assoc ["returnKind",`String "void"] -> Ok Window.Void_return
        | returned ->
          let* pairs=object_ ["returnKind";"value"] returned in
          if List.assoc "returnKind" pairs=`String "value"
          then Ok (Window.Value_return (List.assoc "value" pairs)) else Error `Missing in
      let* start_reply=field "startReply" values in let* end_reply=field "endReply" values in
      let* events=field "events" values in
      Window.classify bootstrap ~current ~returned ~start_reply ~end_reply ~events |> Result.map_error (fun reason -> `Reason reason) in
    (* Missing native observations after entry cannot prove no effect. Later
       cleanup is deliberately not part of the native classifier above. *)
    match classify () with
    | Ok completion -> Ok (Completed {expected;completion;cleanup=cleanup values})
    | Error (`Reason reason) -> Ok (Entered_unconfirmed {index;reason})
    | Error `Missing -> Ok (Entered_unconfirmed {index;reason=Window.Native_failure})
let public_failure (failure:failure) = Window.public_unconfirmed ~index:failure.index failure.reason

let failure_reason (failure:failure) = failure.reason
