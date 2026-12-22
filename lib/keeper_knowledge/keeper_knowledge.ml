module Laws = Keeper_knowledge_laws

type text = string

let text words =
  if String.exists (function '\n' | '\r' -> true | _ -> false) words
  then Error "the words of an item are one line"
  else if String.equal (String.trim words) ""
  then Error "the words of an item are blank"
  else Ok words
;;

let text_to_yojson words = `String words

let text_of_yojson = function
  | `String words -> text words
  | (_ : Yojson.Safe.t) -> Error "the words of an item are a string"
;;

type kind = Laws.kind =
  | Constraint
  | Preference
  | Decision
  | Lesson
  | Commitment
[@@deriving yojson]

type scope =
  | Keeper_wide
  | Actor of string
[@@deriving yojson]

type source =
  | Task of string
  | Goal of string
[@@deriving yojson]

type binding =
  | Standing
  | Until_ends of source
[@@deriving yojson]

type evidence =
  { row : string
  ; private_to : string option
  }

type status = Laws.status =
  | Active
  | Superseded of int * int
  | Retracted of int

type item =
  { id : int
  ; kind : kind
  ; scope : scope
  ; binding : binding
  ; text : text
  ; evidence : evidence list
  ; status : status
  }

type store =
  { next_id : int
  ; answers : int
  ; read_to : int
  ; items : item list
  }

let empty = { next_id = 0; answers = 0; read_to = 0; items = [] }
let line text = "- " ^ text ^ "\n"

type question =
  { shown : int list
  ; rows : evidence list
  ; upto : int
  }

type operation =
  | Create of
      { kind : kind
      ; scope : scope
      ; binding : binding
      ; text : text
      ; cites : string list
      }
  | Confirm of
      { item : int
      ; cites : string list
      }
  | Revise of
      { item : int
      ; text : text
      ; cites : string list
      }
  | Merge of
      { items : int list
      ; kind : kind
      ; scope : scope
      ; binding : binding
      ; text : text
      ; cites : string list
      }
  | Retract of { item : int }
[@@deriving yojson]

type source_state = Laws.source_state =
  | Open
  | Ended
  | Unreadable

type refusal = Laws.refusal =
  | Not_shown of int
  | Unknown of int
  | Not_active of int
  | Source_ended of int
  | Source_unreadable of int
  | No_evidence
  | Evidence_outside_question
  | Wider_than_question
  | Binding_ended
  | Binding_unreadable
  | Core_full

(* The numbers the laws use for names. They last for one call. *)
module Numbers = struct
  type 'a t =
    { number : ('a, int) Hashtbl.t
    ; name : 'a Dynarray.t
    }

  let create () = { number = Hashtbl.create 64; name = Dynarray.create () }

  let number t name =
    match Hashtbl.find_opt t.number name with
    | Some number -> number
    | None ->
      let number = Dynarray.length t.name in
      Dynarray.add_last t.name name;
      Hashtbl.add t.number name number;
      number
  ;;

  let name t number = Dynarray.get t.name number
end

type numbers =
  { actors : string Numbers.t
  ; sources : source Numbers.t
  ; rows : string Numbers.t
  }

let numbers () =
  { actors = Numbers.create (); sources = Numbers.create (); rows = Numbers.create () }
;;

let scope_in n = function
  | Keeper_wide -> Laws.Keeper_wide
  | Actor person -> Laws.Actor (Numbers.number n.actors person)
;;

let scope_out n = function
  | Laws.Keeper_wide -> Keeper_wide
  | Laws.Actor person -> Actor (Numbers.name n.actors person)
;;

let binding_in n = function
  | Standing -> Laws.Standing
  | Until_ends source -> Laws.Until_ends (Numbers.number n.sources source)
;;

let binding_out n = function
  | Laws.Standing -> Standing
  | Laws.Until_ends source -> Until_ends (Numbers.name n.sources source)
;;

let evidence_in n { row; private_to } =
  { Laws.row = Numbers.number n.rows row
  ; private_to = Option.map (Numbers.number n.actors) private_to
  }
;;

let evidence_out n { Laws.row; private_to } =
  { row = Numbers.name n.rows row
  ; private_to = Option.map (Numbers.name n.actors) private_to
  }
;;

let size text = String.length (line text)

let item_in n { id; kind; scope; binding; text; evidence; status } =
  { Laws.kid = id
  ; kkind = kind
  ; kscope = scope_in n scope
  ; kbind = binding_in n binding
  ; kbytes = size text
  ; kevidence = List.map (evidence_in n) evidence
  ; kstatus = status
  }
;;

let store_in n { next_id; answers; read_to; items } =
  { Laws.next_id; answers; read_to; items = List.map (item_in n) items }
;;

let operation_in n operation =
  let cited = List.map (Numbers.number n.rows) in
  match operation with
  | Create { kind; scope; binding; text; cites } ->
    Laws.Create (kind, scope_in n scope, binding_in n binding, size text, cited cites)
  | Confirm { item; cites } -> Laws.Confirm (item, cited cites)
  | Revise { item; text; cites } -> Laws.Revise (item, size text, cited cites)
  | Merge { items; kind; scope; binding; text; cites } ->
    Laws.Merge (items, kind, scope_in n scope, binding_in n binding, size text, cited cites)
  | Retract { item } -> Laws.Retract item
;;

let state_of n source_state source = source_state (Numbers.name n.sources source)

module By_id = Map.Make (Int)

let by_id items = By_id.of_list (List.map (fun item -> item.id, item) items)

(* The words of every item after an answer whose operations were all
   applied, in order. Each [Create] and [Merge] took the next number. *)
let texts { next_id; items; _ } operations =
  let before = By_id.map (fun item -> item.text) (by_id items) in
  let _, after =
    List.fold_left
      (fun (next_id, texts) -> function
         | Create { text; _ } | Merge { text; _ } -> next_id + 1, By_id.add next_id text texts
         | Revise { item; text; _ } -> next_id, By_id.add item text texts
         | Confirm _ | Retract _ -> next_id, texts)
      (next_id, before)
      operations
  in
  after
;;

let commit ~capacity ~source_state { shown; rows; upto } store operations =
  let n = numbers () in
  let question = { Laws.shown; units = List.map (evidence_in n) rows; upto } in
  let after, refusals =
    Laws.commit_answer
      (fun scope -> capacity (scope_out n scope))
      (state_of n source_state)
      question
      (store_in n store)
      (List.map (operation_in n) operations)
  in
  match refusals with
  | _ :: _ -> Error refusals
  | [] ->
    let texts = texts store operations in
    let item { Laws.kid; kkind; kscope; kbind; kbytes = _; kevidence; kstatus } =
      { id = kid
      ; kind = kkind
      ; scope = scope_out n kscope
      ; binding = binding_out n kbind
      ; text = By_id.find kid texts
      ; evidence = List.map (evidence_out n) kevidence
      ; status = kstatus
      }
    in
    let { Laws.next_id; answers; read_to; items } = after in
    Ok { next_id; answers; read_to; items = List.map item items }
;;

let in_effect ~source_state item =
  let n = numbers () in
  Laws.in_effect (state_of n source_state) (item_in n item)
;;

type audience =
  | Shared
  | Alone_with of string

type turn =
  { heard_by : audience
  ; works : source list
  }

let audience_in n = function
  | Shared -> Laws.Shared
  | Alone_with person -> Laws.Alone_with (Numbers.number n.actors person)
;;

let recall ~source_state { heard_by; works } store ~ranked ~room =
  let n = numbers () in
  let turn =
    { Laws.heard_by = audience_in n heard_by; works = List.map (Numbers.number n.sources) works }
  in
  let items = by_id store.items in
  Laws.recall (state_of n source_state) turn (store_in n store) ranked room
  |> List.map (fun { Laws.kid; _ } -> By_id.find kid items)
;;

let valid store = Laws.valid (store_in (numbers ()) store)
