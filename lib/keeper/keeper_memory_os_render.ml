open Keeper_memory_os_types

let recorded_at fact = Masc_domain.iso8601_of_unix_seconds fact.first_seen

(* A Board source is rendered as the ids the Board tools accept, so the model
   can open it; no prose is added here. *)
let basis_label fact =
  match fact.basis with
  | Observed Transcript -> "observed"
  | Observed (Personal _) -> "personal"
  | Observed (Board { post_id; comment_id = None }) ->
    Printf.sprintf "observed board=%s" (Board_types.Post_id.to_string post_id)
  | Observed (Board { post_id; comment_id = Some comment_id }) ->
    Printf.sprintf
      "observed board=%s comment=%s"
      (Board_types.Post_id.to_string post_id)
      (Board_types.Comment_id.to_string comment_id)
  | Derived _ -> "derived"
;;

let format_fact ~include_memory_ids fact =
  let identity =
    if include_memory_ids && is_ordinary fact then " memory_id=" ^ memory_id fact else ""
  in
  Printf.sprintf
    "- [category=%s recorded=%s origin=%s basis=%s%s] %s"
    (category_to_string fact.category)
    (recorded_at fact)
    (origin_kind_to_string fact.origin.kind)
    (basis_label fact)
    identity
    fact.claim
;;

let render_fact = format_fact ~include_memory_ids:false

let render_facts ?(include_memory_ids = false) facts =
  facts |> List.map (format_fact ~include_memory_ids) |> String.concat "\n"
;;

let facts_payload_bytes ~ordinary_facts ~source_lines =
  List.filter_map (fun fact -> if is_ordinary fact then Some (render_fact fact) else None)
    ordinary_facts
  @ source_lines
  |> String.concat "\n"
  |> String.length
;;

type facts_source_usage =
  | No_source_memory
  | Source_memory of { bytes : int }

type facts_budget =
  { maximum_bytes : int
  ; ordinary_bytes : int
  ; source : facts_source_usage
  ; total_bytes : int
  }

let measure_facts_budget ~maximum_bytes ~ordinary_facts ~source_lines =
  { maximum_bytes
  ; ordinary_bytes = facts_payload_bytes ~ordinary_facts ~source_lines:[]
  ; source =
      (match source_lines with
       | [] -> No_source_memory
       | _ :: _ ->
         Source_memory { bytes = facts_payload_bytes ~ordinary_facts:[] ~source_lines })
  ; total_bytes = facts_payload_bytes ~ordinary_facts ~source_lines
  }
;;

let facts_budget_fits budget = budget.total_bytes <= budget.maximum_bytes

let hard_backstop_multiplier = 4

let hard_backstop_bytes ~maximum_bytes =
  if maximum_bytes <= 0
  then 0
  else if maximum_bytes > max_int / hard_backstop_multiplier
  then max_int
  else maximum_bytes * hard_backstop_multiplier
;;

type molt_receiver_unavailable_reason =
  | Receiver_uninstalled
  | Receiver_stopped

type facts_budget_outcome =
  | Within_threshold of facts_budget
  | Molt_recommended of facts_budget
  | Backstop_exceeded of
      { budget : facts_budget
      ; hard_limit_bytes : int
      ; reason : molt_receiver_unavailable_reason
      }

let receiver_unavailable_label = function
  | Receiver_uninstalled -> "uninstalled"
  | Receiver_stopped -> "stopped"
;;

let backstop_rejection_message ~budget ~hard_limit_bytes ~reason =
  Printf.sprintf
    "memory os emergency backstop exceeded: payload=%d bytes exceeds hard_backstop=%d bytes \
     (%dx soft threshold=%d bytes) while Librarian molt receiver is %s; resume/install \
     Librarian or retract facts before growing further"
    budget.total_bytes
    hard_limit_bytes
    hard_backstop_multiplier
    budget.maximum_bytes
    (receiver_unavailable_label reason)
;;

let on_molt_requested
    : (keeper_id:string -> facts_budget -> unit) option Atomic.t
  =
  Atomic.make None
;;

let is_molt_receiver_stopped : (keeper_id:string -> bool) option Atomic.t =
  Atomic.make None
;;

(* The uninstalled-receiver warning names a (keeper_id, maximum_bytes)
   combination once per uninstall episode: while nothing consumes the molt
   signal every growing commit is past the threshold, and one line per commit
   buried the log (#54391 review, CR 07:03:00Z item 3). Registering or
   clearing the receiver starts a new episode. *)
module Warned_budget = Set.Make (struct
    type t = string * int

    let compare (keeper_a, bytes_a) (keeper_b, bytes_b) =
      match String.compare keeper_a keeper_b with
      | 0 -> Int.compare bytes_a bytes_b
      | order -> order
    ;;
  end)

let uninstalled_receiver_warned : Warned_budget.t Atomic.t = Atomic.make Warned_budget.empty
let uninstalled_receiver_warnings = Atomic.make 0

let rec claim_uninstalled_receiver_warning key =
  let before = Atomic.get uninstalled_receiver_warned in
  if Warned_budget.mem key before
  then false
  else if Atomic.compare_and_set uninstalled_receiver_warned before (Warned_budget.add key before)
  then (
    Atomic.incr uninstalled_receiver_warnings;
    true)
  else claim_uninstalled_receiver_warning key
;;

let uninstalled_receiver_warning_count () = Atomic.get uninstalled_receiver_warnings

let reset_uninstalled_receiver_warnings_for_testing () =
  Atomic.set uninstalled_receiver_warned Warned_budget.empty;
  Atomic.set uninstalled_receiver_warnings 0
;;

let set_on_molt_requested cb =
  Atomic.set uninstalled_receiver_warned Warned_budget.empty;
  Atomic.set on_molt_requested cb
;;
let set_is_molt_receiver_stopped cb = Atomic.set is_molt_receiver_stopped cb

let evaluate_facts_budget ~keeper_id ~previous_bytes ~ordinary_facts ~source_lines =
  let budget =
    measure_facts_budget
      ~maximum_bytes:(Env_config.KeeperMemoryOs.facts_max_bytes ())
      ~ordinary_facts
      ~source_lines
  in
  if facts_budget_fits budget || budget.total_bytes <= previous_bytes
  then Within_threshold budget
  else (
    let unavailable_reason =
      match Atomic.get on_molt_requested with
      | None -> Some Receiver_uninstalled
      | Some _ ->
        (match Atomic.get is_molt_receiver_stopped with
         | Some check when check ~keeper_id -> Some Receiver_stopped
         | Some _ | None -> None)
    in
    match unavailable_reason with
    | None -> Molt_recommended budget
    | Some reason ->
      let hard_limit_bytes = hard_backstop_bytes ~maximum_bytes:budget.maximum_bytes in
      (* A decision, not a report: a caller that refuses the commit returns
         [backstop_rejection_message] as its error, and the Librarian, which
         commits first and only reads the outcome as a molt trigger, must not
         log a refusal that did not happen (#54391 review, CR 07:03:00Z
         item 4). *)
      if budget.total_bytes > hard_limit_bytes
      then Backstop_exceeded { budget; hard_limit_bytes; reason }
      else Molt_recommended budget)
;;

let notify_molt_if_recommended ~keeper_id = function
  | Within_threshold _ | Backstop_exceeded _ -> ()
  | Molt_recommended budget ->
    (match Atomic.get on_molt_requested with
     | None ->
       if claim_uninstalled_receiver_warning (keeper_id, budget.maximum_bytes)
       then
         Log.Keeper.warn
           ~keeper_name:keeper_id
           "memory os structural molt recommended (payload=%d bytes threshold=%d bytes) \
            but molt receiver is uninstalled; emergency hard backstop enforced at %d bytes \
            (warned once per keeper and threshold until a receiver is registered)"
           budget.total_bytes
           budget.maximum_bytes
           (hard_backstop_bytes ~maximum_bytes:budget.maximum_bytes)
     | Some cb ->
       (try cb ~keeper_id budget with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Log.Keeper.warn
            ~keeper_name:keeper_id
            "memory os structural molt notification failed: %s"
            (Printexc.to_string exn)))
;;

(* A Recall sentence kept under config/prompts (the context.memory_os_recall
   slots of keeper.md), as one reading of the registry found it: wording that
   renders with the names its line supplies, or the reason there is none. The
   digest hashes the reading and renders from the same one, so its hash and
   its text never come from two versions of a fragment, and the reason a line
   gives in place of its wording is under the hash as well.

   Whatever stops the registry from answering becomes the reading's reason, so
   a fragment never raises into Recall's own failure branch, which renders
   fragments too. Cancellation passes through. *)
type resolved_fragment =
  { fragment_key : string
  ; reading : (Prompt_registry.prompt_resolution, string) result
  }

(* Whether wording renders depends on the names it is given and never on
   their values, so one rendering against the names settles it for every
   line the reading will produce. *)
let resolve_fragment ?required_variables ~variables fragment_key =
  { fragment_key
  ; reading =
      (match Prompt_registry.resolve_prompt fragment_key with
       | resolution ->
         Result.map
           (fun (_ : string) -> resolution)
           (Prompt_registry.render_resolved_prompt_template
              ?required_variables
              fragment_key
              resolution
              (List.map (fun name -> name, "") variables))
       | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
       | exception exn -> Error (Printexc.to_string exn))
  }
;;

let fragment_identity { reading; _ } =
  match reading with
  | Ok resolution -> "template:" ^ resolution.effective
  | Error reason -> "no wording:" ^ reason
;;

(* When the reading holds no wording, its line carries the key, the reason and
   the values it was given: the wording can be restored later, a count the
   keeper never saw cannot, and a dropped line would read as an absent
   condition. Nothing is logged here, so a caller may render a line only to
   measure it. *)
let resolved_fragment_line { fragment_key; reading } vars =
  let rendered =
    Result.bind reading (fun resolution ->
      Prompt_registry.render_resolved_prompt_template fragment_key resolution vars)
  in
  Result.map_error
    (fun reason ->
       String.concat
         " "
         ((fragment_key ^ ": " ^ reason)
          :: List.map (fun (name, value) -> name ^ "=" ^ value) vars))
    rendered
;;

(* The line that goes to the keeper. One warning per failure line sent. *)
let render_resolved_fragment resolved vars =
  match resolved_fragment_line resolved vars with
  | Ok text -> text
  | Error failure_line ->
    Log.Keeper.warn "memory recall fragment did not render: %s" failure_line;
    failure_line
;;

let fragment key vars =
  render_resolved_fragment (resolve_fragment ~variables:(List.map fst vars) key) vars
;;
