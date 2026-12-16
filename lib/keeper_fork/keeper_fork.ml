module Laws = Keeper_fork_laws

type request =
  { turn : string
  ; call : string
  ; resource : string option
  ; channel : Yojson.Safe.t option
  }

type invitation =
  { installation : string
  ; output : string
  ; event : string
  ; channel_id : string
  ; thread : string
  ; ask : string
  ; revision : string
  }

type delivery = { installation : string; output : string; event : string }
type source =
  | Thought of request
  | Panel_delivery of delivery
  | Panel of invitation
  | Dialogue of Keeper_fork_dialogue.t

type input =
  { keeper : string
  ; trace : string
  ; parent : string
  ; task : string option
  ; basis : string option
  ; persona : string
  ; route : string
  ; subject : string
  ; context : string
  ; source : source
  }

type draft =
  { text : string
  ; runtime : string
  ; input_tokens : int option
  ; output_tokens : int option
  }

type phase = (draft, string, string) Laws.phase
type outcome = (draft, string, string) Laws.outcome

type resource =
  | Independent of string
  | Ordered of string
  | Conversation of string * string * string
  | Room of string Laws.conversation_key

let same_resource a b =
  match a, b with
  | Independent x, Independent y | Ordered x, Ordered y -> String.equal x y
  | Conversation (a, b, c), Conversation (x, y, z) ->
    String.equal a x && String.equal b y && String.equal c z
  | Room x, Room y -> Laws.same_conversation String.equal x y
  | Independent _, (Ordered _ | Conversation _ | Room _)
  | Ordered _, (Independent _ | Conversation _ | Room _)
  | Conversation _, (Independent _ | Ordered _ | Room _)
  | Room _, (Independent _ | Ordered _ | Conversation _) -> false
;;

let digest json =
  Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string json)))
;;

let thought_id ~keeper ~trace ~turn ~call =
  digest (`List [`String keeper; `String trace; `String "turn"; `String turn; `String call])
;;

let panel_id ~keeper ~event = digest (`List [`String keeper; `String "panel"; `String event])

let dialogue_id ~keeper ~operation =
  digest (`List [`String keeper; `String "dialogue"; `String operation])
;;

let id i =
  match i.source with
  | Thought r ->
    thought_id ~keeper:i.keeper ~trace:i.trace ~turn:r.turn ~call:r.call
  | Dialogue d -> dialogue_id ~keeper:i.keeper ~operation:(Keeper_fork_dialogue.operation d.address)
  | Panel p -> panel_id ~keeper:i.keeper ~event:p.event
  | Panel_delivery p -> panel_id ~keeper:i.keeper ~event:p.event
;;

let resource i =
  match i.source with
  | Panel_delivery _ | Thought { resource = None; _ } -> Independent (id i)
  | Thought { resource = Some key; _ } -> Ordered key
  | Dialogue d -> Room (Keeper_fork_dialogue.key d.address)
  | Panel p -> Conversation (p.installation, p.channel_id, p.thread)
;;

let owned ~trace ~uid i =
  let same_trace = String.equal trace i.trace in
  match i.source with
  | Dialogue d -> Laws.same_dialogue_owner String.equal same_trace d.uid uid
  | Thought _ | Panel _ | Panel_delivery _ -> same_trace
;;

let scope i = match i.source with Thought _ -> Laws.Private | Panel _ | Panel_delivery _ | Dialogue _ -> Laws.Scoped

let ( let* ) = Result.bind
let map_option f = function None -> `Null | Some x -> f x
let str s = `String s
let nonblank s = String.trim s <> ""
let optional_string = function
  | `Null -> Ok None
  | `String s when nonblank s -> Ok (Some s)
  | _ -> Error "invalid optional fork field"
;;

let source_to_json = function
  | Dialogue d -> `List [str "dialogue"; Keeper_fork_dialogue.to_json d]
  | Thought r ->
    `List [ str "turn"; str r.turn; str r.call; map_option str r.resource;
            map_option Fun.id r.channel ]
  | Panel_delivery p ->
    `List [str "delivery";str p.installation;str p.output;str p.event]
  | Panel p ->
    `List [ str "panel"; str p.installation; str p.output; str p.event;
            str p.channel_id; str p.thread; str p.ask;
            str p.revision ]
;;

let source_of_json = function
  | `List [`String "dialogue"; data] ->
    Result.map (fun d -> Dialogue d) (Keeper_fork_dialogue.of_json data)
  | `List [ `String "turn"; `String turn; `String call; resource; channel ]
    when nonblank turn && nonblank call ->
    let* resource = optional_string resource in
    let* channel =
      match channel with
      | `Null -> Ok None
      | `Assoc _ as value -> Ok (Some value)
      | _ -> Error "invalid fork continuation"
    in
    Ok (Thought { turn; call; resource; channel })
  | `List [ `String "delivery"; `String installation; `String output; `String event ]
    when List.for_all nonblank [installation;output;event] ->
    Ok (Panel_delivery {installation;output;event})
  | `List [ `String "panel"; `String installation; `String output; `String event;
            `String channel_id; `String thread; `String ask;
            `String revision ]
    when List.for_all nonblank [installation; output; event; channel_id; thread; ask; revision] ->
    Ok (Panel { installation; output; event; channel_id; thread; ask; revision })
  | _ -> Error "invalid fork source"
;;

let invitation_to_json p = source_to_json (Panel p)

let invitation_of_json json =
  let* source = source_of_json json in
  match source with
  | Panel p -> Ok p
  | Panel_delivery _ | Thought _ | Dialogue _ -> Error "expected a resolved invitation"
;;

(* The fixed tuple is the private store format. Public projections below
   use named fields. No optional field can silently shift position. *)
let input_to_json i =
  `List [str i.keeper; str i.trace; str i.parent; map_option str i.task;
         map_option str i.basis; str i.persona; str i.route; str i.subject;
         str i.context; source_to_json i.source]
;;

let input_of_json = function
  | `List [`String keeper; `String trace; `String parent; task; basis; `String persona;
           `String route; `String subject; `String context; source]
    when List.for_all nonblank [keeper; trace; parent; route; subject; context] ->
    let* task = optional_string task in
    let* basis = optional_string basis in
    let* source = source_of_json source in
    (match source with
     | Thought r when not (String.equal r.turn parent) -> Error "mismatched parent turn"
     | Panel_delivery p when not (String.equal p.event parent) -> Error "mismatched panel delivery"
     | Dialogue d when not (String.equal parent (Keeper_fork_dialogue.audience d)) ->
       Error "mismatched conversation audience"
     | Dialogue _ when task <> None || basis <> None ->
       Error "a conversation cannot carry a private task"
     | Thought _ | Panel _ | Panel_delivery _ | Dialogue _ ->
       Ok { keeper; trace; parent; task; basis; persona; route; subject; context; source })
  | _ -> Error "invalid fork snapshot"
;;

let optional_tokens = function
  | `Null -> Ok None
  | `Int n when n >= 0 -> Ok (Some n)
  | _ -> Error "invalid fork token observation"
;;

let draft_to_json d =
  let tokens = map_option (fun n -> `Int n) in
  `Assoc [ "text", str d.text; "runtime", str d.runtime;
           "input_tokens", tokens d.input_tokens; "output_tokens", tokens d.output_tokens ]
;;

let draft_of_json = function
  | `Assoc [ "text", `String text; "runtime", `String runtime;
             "input_tokens", used; "output_tokens", made ]
    when nonblank text && nonblank runtime ->
    let* input_tokens = optional_tokens used in
    let* output_tokens = optional_tokens made in
    Ok { text; runtime; input_tokens; output_tokens }
  | _ -> Error "invalid fork answer"
;;

let result_to_json (o : outcome) =
  let fields state more = `Assoc (("state", str state) :: more) in
  match o with
  | Proposed d -> fields "proposed" ["answer", draft_to_json d]
  | Applied (d, r) -> fields "applied" ["answer", draft_to_json d; "receipt", str r]
  | Failed p -> fields "failed" ["reason", str p]
  | Cancelled -> fields "cancelled" []
  | Uncertain (d, p) -> fields "uncertain" ["answer", draft_to_json d; "reason", str p]
;;

let phase_name (s : phase) =
  match s with
  | Awaiting_snapshot -> "awaiting_snapshot"
  | Waiting -> "waiting"
  | Running -> "running"
  | Stopping -> "stopping"
  | Dispatching _ -> "dispatching"
  | Ready _ -> "ready"
  | Joined _ -> "joined"
;;

let basis_for i basis =
  match i.basis, basis with
  | Some before, Some now when String.equal before now -> Laws.Same_basis
  | Some _, Some _ -> Changed_basis
  | (Some _ | None), None | None, Some _ -> Missing_basis
;;

let pocket i ~sequence ~basis result =
  let relevance = basis_for i basis in
  let origin =
    match i.source with
    | Thought r -> `Assoc ["tool_use_id", str r.call; "resource", map_option str r.resource]
    | Dialogue d -> `Assoc ["network",str (Keeper_fork_dialogue.network d.address)]
    | Panel_delivery p -> `Assoc ["webhook_event_id",str p.event]
    | Panel p ->
      `Assoc ["webhook_event_id", str p.event; "ask_id", str p.ask;
              "channel", str p.channel_id; "thread_id", str p.thread]
  in
  `Assoc [ "fork_id", str (id i); "sequence", str (Int64.to_string sequence);
           "parent", str i.parent; "source", origin; "task_at_fork", map_option str i.task;
           "subject", str i.subject;
           "basis", str (match Laws.relevance_of relevance with
                         | Current -> "current" | Historical -> "historical");
           "result", result_to_json result ]
;;

let previous_pocket ~target prior ~sequence ~basis result =
  let same_task = Option.equal String.equal target.task prior.task
                  && basis_for target basis = Laws.Same_basis in
  match Laws.project_previous (basis_for prior basis) same_task true with
  | Inline_proposal -> pocket prior ~sequence ~basis result
  | Historical_link | Capacity_link ->
    `Assoc ["fork_id", str (id prior); "sequence", str (Int64.to_string sequence);
            "basis", str "historical"]
;;
